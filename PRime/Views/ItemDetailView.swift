import OSLog
import SwiftUI

struct ItemDetailView: View {
    let store: AppStore
    private static let performance = Logger(subsystem: "io.github.ahadbukhari.PRime", category: "Performance")

    @State private var item: WorkItem
    @State private var detail: ItemDetail?
    @State private var showingCachedDetail = false
    @State private var tab = 0
    @State private var comment = ""
    @State private var preview = false
    @FocusState private var commentFocused: Bool
    @State private var isLoading = false
    @State private var depth = DetailDepth()
    /// Identifies the latest load, so a slower earlier one cannot overwrite it.
    @State private var loadRequest = 0
    private enum Operation { case changeState, comment, update }
    @State private var operation: Operation?
    private var isActing: Bool { operation != nil }
    @State private var message: String?
    @State private var failed = false
    @State private var pendingMerge: PendingMerge?
    /// The title being typed, while it is being edited.
    @State private var titleDraft: String?
    @FocusState private var titleFocused: Bool
    @State private var confirmClose = false
    @State private var composer = ReviewComposer()
    @State private var files = FilesModel()
    @State private var reviewing: ReviewRequest?
    /// Whether the review summary was taken from the comment box, which is then emptied on sending.
    @State private var summaryFromCommentBox = false
    @AppStorage("mergeMethod") private var preferredMethod = MergeMethod.merge

    init(item: WorkItem, store: AppStore) {
        self.store = store
        _item = State(initialValue: item)
    }

    private var isOwn: Bool { item.author == store.viewer?.login }
    private var isOpen: Bool { item.state == .open }
    private var canAct: Bool { detail != nil && !showingCachedDetail && !isActing && !store.isDemo }
    private var trimmedComment: String { comment.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var draftCount: Int { store.reviewDrafts[item.id]?.comments.count ?? 0 }

    private var management: PRManagement { detail?.management ?? PRManagement() }

    private struct PendingMerge: Identifiable {
        let method: MergeMethod
        var isAutoMerge = false
        var id: String { "\(method.rawValue):\(isAutoMerge)" }
    }

    private struct ReviewRequest: Identifiable {
        let verdict: ReviewVerdict
        var id: String { verdict.rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            DetailBar(store: store, url: item.url) {
                Avatar(url: item.authorAvatar, login: item.repo.isEmpty ? item.author : item.repo, size: 20)
                Text(item.reference).lineLimit(1)
            } actions: {
                if operation == .update || (showingCachedDetail && isLoading) {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(isLoading ? "Loading details" : "Updating item")
                }
                if item.kind != .draft && item.state != .merged {
                    Button {
                        if isOpen {
                            confirmClose = true
                        } else {
                            perform("Reopened #\(item.number).", kind: .changeState) { [item] in try await store.service.setState(item, open: true) }
                        }
                    } label: {
                        LoadingLabel(isOpen ? "Close" : "Reopen", working: "Updating Status…",
                                     isWorking: operation == .changeState,
                                     systemImage: isOpen ? "xmark.circle" : "arrow.uturn.backward.circle")
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .disabled(!canAct)
                }
            }
            if let message {
                HStack {
                    Image(systemName: failed ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .foregroundStyle(failed ? .red : .green)
                    Text(message)
                    Spacer()
                    if failed && showingCachedDetail {
                        Button("Retry") { Task { if await load() { self.message = nil } } }
                            .disabled(isLoading)
                    }
                    Button("Dismiss") { self.message = nil }
                }
                .padding(10)
                .background((failed ? Color.red : .green).opacity(0.1))
            }
            if tab == 0 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        if item.kind == .pullRequest {
                            actions
                        }
                        fields
                        if item.kind == .pullRequest {
                            sectionPicker
                        }
                        conversation
                        Text("Last updated \(item.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(24)
                    .frame(maxWidth: 860)
                    .frame(maxWidth: .infinity)
                }
            } else {
                filesHeader
                FilesView(item: item, model: files, isLoading: isLoading, detail: detail, paging: paging,
                          filePages: depth.filePages, review: diffReview) {
                    show($0, failed: true)
                }
            }
            if item.kind == .pullRequest && detail != nil && !showingCachedDetail && (tab == 1 || draftCount > 0) {
                ReviewBar(count: draftCount) {
                    store.clearDrafts(of: item)
                    composer.close()
                } finish: {
                    reviewing = ReviewRequest(verdict: .comment)
                }
            }
            if item.kind != .draft && tab == 0 {
                commentBox
            }
        }
        .sheet(item: $reviewing, onDismiss: {
            // Cancelled: what came from the comment box goes back there, edits included.
            guard summaryFromCommentBox else { return }
            (comment, composer.summary, summaryFromCommentBox) = (composer.summary, "", false)
        }) { request in
            ReviewSheet(item: item, store: store, composer: composer, verdict: request.verdict) { verdict in
                if summaryFromCommentBox { comment = "" }
                summaryFromCommentBox = false
                show(verdict.success, failed: false)
                Task {
                    await load()
                    await store.refresh(everything: false)
                }
            }
        }
        .sheet(item: $pendingMerge) { pending in
            MergeSheet(item: item, method: pending.method, isAutoMerge: pending.isAutoMerge, store: store) { message in
                if pending.isAutoMerge {
                    manage("Auto-merge enabled for #\(item.number).") { [item] in
                        try await store.service.enableAutoMerge(item, method: pending.method, message: message)
                    }
                } else {
                    perform("Merged #\(item.number).") { [item] in
                        try await store.service.merge(item, method: pending.method, message: message)
                    }
                }
            }
        }
        .confirmationDialog("Close #\(item.number)\(item.kind == .pullRequest ? " without merging" : "")?",
                            isPresented: $confirmClose) {
            Button("Close", role: .destructive) {
                perform("Closed #\(item.number).", kind: .changeState) { [item] in try await store.service.setState(item, open: false) }
            }
        }
        .task { await openDetail() }
        .onChange(of: tab) {
            if tab == 0 { store.isDetailExpanded = false }
            guard item.kind == .pullRequest else { return }
            var position = store.reviewPositions[item.id] ?? ReviewPosition()
            position.showsFiles = tab == 1
            store.reviewPositions[item.id] = position
            store.saveWorkspace()
        }
        .onDisappear { store.isDetailExpanded = false }
    }

    private var fileCount: String {
        guard let detail else { return "0" }
        return detail.unloadedFiles > 0 ? "\(detail.files.count) of \(detail.totalFiles)" : "\(detail.files.count)"
    }

    private var paging: DetailPaging {
        DetailPaging(isLoading: isLoading, moreFiles: { loadMore(\.filePages, by: 3) },
                     olderHistory: { loadMore(\.timelinePages) }, olderThreads: { loadMore(\.threadPages) })
    }

    private func loadMore(_ part: WritableKeyPath<DetailDepth, Int>, by pages: Int = 1) {
        guard !isLoading else { return }
        depth[keyPath: part] += pages
        isLoading = true
        Task {
            if await !load() { depth[keyPath: part] -= pages }
        }
    }

    private var sectionPicker: some View {
        Picker("Section", selection: $tab) {
            Text("Conversation").tag(0)
            Text("Files (\(fileCount))").tag(1)
        }
        .segmentedStyle()
    }

    /// The diff gets the height, so the Files tab keeps only the title and the way back.
    private var filesHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .help(item.title)
            HStack(spacing: 10) {
                sectionPicker
                Spacer(minLength: 0)
                Button(store.isDetailExpanded ? "Restore Columns" : "Expand Diff",
                       systemImage: store.isDetailExpanded ? "arrow.down.right.and.arrow.up.left"
                           : "arrow.up.left.and.arrow.down.right") {
                    store.isDetailExpanded.toggle()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(store.isDetailExpanded ? "Bring back the sidebar and list" : "Give the diff the whole window")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            ItemTile(item: item, size: 68)
            VStack(alignment: .leading, spacing: 6) {
                title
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

    @ViewBuilder
    private var title: some View {
        if let draft = titleDraft {
            HStack(spacing: 8) {
                TextField("Title", text: Binding { draft } set: { titleDraft = $0 })
                    .textFieldStyle(.plain)
                    .font(.system(size: 15, weight: .semibold))
                    .focused($titleFocused)
                    .onSubmit(saveTitle)
                    .onExitCommand { titleDraft = nil }
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(Theme.surface, in: .rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
                    .accessibilityLabel("Title")
                Button("Save", action: saveTitle)
                    .buttonStyle(ActionStyle(prominent: true))
                    .disabled(!canSaveTitle)
                    .help(store.isDemo ? "Actions are turned off while showing demo data." : "Save title (↩)")
                Button("Cancel") { titleDraft = nil }
                    .buttonStyle(ActionStyle(color: .primary))
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.title).font(.system(size: 22, weight: .bold)).textSelection(.enabled)
                if management.canEditTitle {
                    Button("Edit Title", systemImage: "pencil") {
                        titleDraft = item.title
                        titleFocused = true
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Edit title")
                }
            }
        }
    }

    private var trimmedTitle: String { (titleDraft ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSaveTitle: Bool { canAct && !trimmedTitle.isEmpty && trimmedTitle != item.title }

    private func saveTitle() {
        guard canSaveTitle else { return }
        let newTitle = trimmedTitle
        // The editor stays open, with what was typed, if GitHub refuses.
        manage("Title updated.", then: { titleDraft = nil }) { [item] in
            try await store.service.setTitle(newTitle, of: item)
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
        if !isOwn && trimmedComment.isEmpty && draftCount == 0 { return "To request changes, write your feedback in the comment box first." }
        return nil
    }

    @ViewBuilder
    private var actions: some View {
        if isOpen {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    MergeButton(methods: item.mergeMethods, commits: item.commitCount, preferred: $preferredMethod,
                                canMerge: !item.isDraftPR && item.mergeable != "CONFLICTING" && canAct
                                    && !item.mergeMethods.isEmpty) { pendingMerge = PendingMerge(method: $0) }

                    if !isOwn {
                        Button("Approve", systemImage: "checkmark") { review(.approve) }
                        .buttonStyle(ActionStyle(color: Color(hex: "1F8F45"), prominent: true))
                        .disabled(!canAct)
                        Button("Request Changes", systemImage: "exclamationmark.bubble") { review(.requestChanges) }
                        .buttonStyle(ActionStyle(color: Color(hex: "C2620A")))
                        .disabled((trimmedComment.isEmpty && draftCount == 0) || !canAct)
                    }
                }
                autoMergeStatus
                branchActions
                if let actionNote {
                    Label(actionNote, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var autoMergeStatus: some View {
        if let autoMerge = management.autoMerge {
            let who = autoMerge.enabledBy.map { " by \($0)" } ?? ""
            Label("Auto-merge was enabled\(who): \(autoMerge.method.label.lowercased()) once requirements are met.",
                  systemImage: "clock.arrow.circlepath")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    /// Getting the pull request ready to merge. Each button appears only when GitHub would allow it.
    @ViewBuilder
    private var branchActions: some View {
        if management.canMarkReady || management.canConvertToDraft || management.canUpdateBranch
            || management.canEnableAutoMerge
            || management.canDisableAutoMerge {
            HStack(spacing: 10) {
                if management.canMarkReady {
                    Button("Ready for Review", systemImage: "checkmark.bubble") {
                        manage("Marked #\(item.number) ready for review.") { [item] in
                            try await store.service.markReadyForReview(item)
                        }
                    }
                }
                if management.canConvertToDraft {
                    Button("Convert to Draft", systemImage: "pencil.and.outline") {
                        manage("Converted #\(item.number) to a draft.") { [item] in
                            try await store.service.convertToDraft(item)
                        }
                    }
                    .help("Mark this pull request as not ready to merge")
                }
                if management.canUpdateBranch {
                    Button("Update Branch", systemImage: "arrow.triangle.2.circlepath") {
                        manage("Branch updated from \(item.baseBranch ?? "its base").") { [item] in
                            try await store.service.updateBranch(item)
                        }
                    }
                    .help("Merge \(item.baseBranch ?? "the base branch") into \(item.headBranch ?? "this branch")")
                }
                if management.canEnableAutoMerge {
                    let method = item.mergeMethods.contains(preferredMethod) ? preferredMethod
                        : item.mergeMethods.first ?? preferredMethod
                    Button("Enable Auto-Merge", systemImage: "clock.arrow.circlepath") {
                        pendingMerge = PendingMerge(method: method, isAutoMerge: true)
                    }
                    .help("\(method.label) once requirements are met. Choose the method beside the merge button.")
                }
                if management.canDisableAutoMerge {
                    Button("Disable Auto-Merge", systemImage: "xmark.circle") {
                        manage("Auto-merge disabled.") { [item] in try await store.service.disableAutoMerge(item) }
                    }
                }
            }
            .buttonStyle(ActionStyle())
            .disabled(!canAct)
        }
    }

    private var listEditing: ListEditing {
        ListEditing(item: item, store: store, canSend: canAct) { list, change in
            manage("Updated \(list.rawValue).") { [item] in try await store.service.apply(change, to: list, of: item) }
        }
    }

    /// Sends a verdict at once, unless line comments are waiting: then the review is shown before it goes.
    private func review(_ verdict: ReviewVerdict) {
        if draftCount > 0 {
            if composer.summary.isEmpty && !trimmedComment.isEmpty {
                composer.summary = comment
                summaryFromCommentBox = true
            }
            reviewing = ReviewRequest(verdict: verdict)
            return
        }
        let note = trimmedComment
        perform(verdict.success, clearsComment: true) { [item] in
            try await store.service.submitReview(item, verdict: verdict, body: note)
        }
    }

    private var commentActions: CommentActions {
        CommentActions(
            canReact: canAct,
            react: { subject, content, add in
                perform(add ? "Reaction added." : "Reaction removed.") {
                    try await store.service.setReaction(content, on: subject, added: add)
                }
            },
            quote: item.kind == .draft ? nil : { quote($0) },
            reply: { thread, body, sent in
                perform("Reply posted.", then: sent) { try await store.service.reply(to: thread.id, body: body) }
            },
            resolve: { thread, resolved in
                perform(resolved ? "Conversation resolved." : "Conversation reopened.") {
                    try await store.service.setResolved(resolved, thread: thread.id)
                }
            })
    }

    private var diffReview: DiffReview {
        var actions = commentActions
        // Quoting writes into the comment box, which the diff doesn't show.
        actions.quote = nil
        return DiffReview(item: item, store: store, composer: composer, threads: detail?.threads ?? [],
                          canWrite: detail != nil && !showingCachedDetail, canPost: canAct,
                          canMarkViewed: !showingCachedDetail, actions: actions) { range, body in
            perform("Comment posted.", then: { composer.close() }) { [item] in
                try await store.service.postLineComment(item, range: range, body: body)
            }
        }
    }

    private var conversation: some View {
        ConversationView(item: item, detail: detail, isLoading: isLoading, actions: commentActions,
                         editing: listEditing, paging: paging)
    }

    private func quote(_ source: ItemComment) {
        let quoted = source.body.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "> \($0)" }
            .joined(separator: "\n")
        comment = (comment.isEmpty ? "" : comment + "\n\n") + "\(quoted)\n\n"
        preview = false
        commentFocused = true
    }

    private var commentBox: some View {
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
                    .segmentedStyle()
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
                    Button {
                        let text = trimmedComment
                        perform("Comment posted.", kind: .comment, clearsComment: true) { [item] in
                            try await store.service.postComment(item, body: text)
                        }
                    } label: {
                        LoadingLabel("Comment", working: "Posting Comment…", isWorking: operation == .comment)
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

    private func openDetail() async {
        guard item.kind == .pullRequest else {
            await load()
            return
        }
        let id = item.id
        let session = store.generation
        let position = store.reviewPositions[id]
        if let position, position.showsFiles {
            depth.filePages = min(max(position.filePages, DetailDepth().filePages), DetailDepth.maxFilePages)
        }

        let started = ContinuousClock.now
        var resumed = false
        if detail == nil, let cached = store.pullRequestDetails[id] {
            apply(cached)
            showingCachedDetail = true
            resumed = resumeReview(position)
            if !store.isDemo {
                Self.logOpen("cached details applied", since: started, filePages: depth.filePages)
            }
        }
        let loaded = await load()
        guard !Task.isCancelled, session == store.generation, loaded, detail != nil else { return }
        if !store.isDemo {
            Self.logOpen(position == nil ? "first open refreshed" : "repeat open refreshed",
                         since: started, filePages: depth.filePages)
        }
        if !resumed, !resumeReview(position), store.reviewPositions[id] == nil {
            store.reviewPositions[id] = ReviewPosition()
        }
    }

    private func resumeReview(_ position: ReviewPosition?) -> Bool {
        guard position?.showsFiles == true else { return false }
        if let path = position?.path, let file = files.files.first(where: { $0.filename == path })
            ?? files.files.first(where: { $0.previous_filename == path }) {
            files.reveal(file.filename)
        }
        tab = 1
        return true
    }

    private func apply(_ loaded: ItemDetail) {
        detail = loaded
        item = loaded.item
        files.update(files: loaded.files, viewed: loaded.viewed)
    }

    private static func logOpen(_ stage: String, since start: ContinuousClock.Instant, filePages: Int) {
        let elapsed = start.duration(to: .now).components
        let milliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        performance.info("Pull request \(stage, privacy: .public) in \(milliseconds, format: .fixed(precision: 1), privacy: .public) ms (\(filePages, privacy: .public) file pages requested)")
    }

    /// False when GitHub couldn't be read.
    @discardableResult
    private func load() async -> Bool {
        guard item.kind != .draft else { return true }
        #if DEBUG
        if store.isDemo {
            let sample = DemoData.detail(for: item, depth: depth)
            detail = sample
            files.update(files: sample.files, viewed: sample.viewed)
            isLoading = false
            return true
        }
        #endif
        loadRequest += 1
        let request = loadRequest
        let session = store.generation
        isLoading = true
        defer { if request == loadRequest { isLoading = false } }
        do {
            let loaded = try await store.service.detail(for: item, depth: depth)
            try Task.checkCancellation()
            guard request == loadRequest, session == store.generation else { return false }
            apply(loaded)
            showingCachedDetail = false
            if item.kind == .pullRequest {
                let patchBytes = loaded.files.reduce(0) { $0 + ($1.patch?.utf8.count ?? 0) }
                if patchBytes <= 4_000_000 {
                    store.pullRequestDetails.store(loaded, for: item.id)
                } else {
                    store.pullRequestDetails.remove(item.id)
                }
            }
            return true
        } catch {
            if !Task.isCancelled { show(error.localizedDescription, failed: true) }
            return false
        }
    }

    /// A change that may be refused halfway, or because the pull request moved on, so it reloads either way.
    private func manage(_ success: String, then: (() -> Void)? = nil, _ action: @escaping () async throws -> Void) {
        perform(success, reloadsOnFailure: true, then: then, action)
    }

    private func perform(_ success: String, kind: Operation = .update,
                         clearsComment: Bool = false, reloadsOnFailure: Bool = false,
                         then: (() -> Void)? = nil, _ action: @escaping () async throws -> Void) {
        guard !isActing, !showingCachedDetail else { return }
        operation = kind
        message = nil
        Task {
            defer { operation = nil }
            do {
                try await action()
                if clearsComment {
                    comment = ""
                    preview = false
                }
                then?()
                show(success, failed: false)
                await load()
                await store.refresh(everything: false)
            } catch {
                show(error.localizedDescription, failed: true)
                if reloadsOnFailure {
                    await load()
                    // Reloading must not replace the reason for the refusal.
                    show(error.localizedDescription, failed: true)
                    await store.refresh(everything: false)
                }
            }
        }
    }

    private func show(_ text: String, failed: Bool) {
        message = text
        self.failed = failed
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
                    Link(destination: url) { Label("Open on GitHub", systemImage: "safari") }
                        .headerButtonStyle()
                        .foregroundStyle(.primary)
                        .help("Open on GitHub")
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 20)
            .frame(height: 52)
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}
