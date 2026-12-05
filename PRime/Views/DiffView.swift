import SwiftUI

/// The comment being typed on the diff, and the review summary that goes with the pending ones.
@Observable
final class ReviewComposer {
    var range: LineRange?
    var text = ""
    /// Set while a pending comment is being rewritten.
    var editing: DraftComment.ID?
    var summary = ""

    func close() {
        (range, text, editing) = (nil, "", nil)
    }

    /// Starts a comment on a line, or with `extending` stretches the open one to it.
    /// What was already typed moves along, unless it belongs to a pending comment.
    func select(_ line: DiffLine, path: String, in lines: [DiffLine], extending: Bool) {
        if extending, let range, range.path == path, let longer = range.extended(to: line, in: lines) {
            self.range = longer
            return
        }
        if editing != nil { close() }
        range = LineRange(path: path, line: line)
    }

    func edit(_ draft: DraftComment) {
        (range, text, editing) = (draft.range, draft.body, draft.id)
    }
}

/// What the diff needs to show comments and take new ones.
struct DiffReview {
    let item: WorkItem
    let store: AppStore
    let composer: ReviewComposer
    var threads: [ReviewThread] = []
    /// Pending comments can be written once the diff has loaded.
    var canWrite = false
    /// Whether anything may be sent to GitHub now.
    var canPost = false
    var actions = CommentActions()
    var postNow: (LineRange, String) -> Void = { _, _ in }

    var drafts: [DraftComment] { store.reviewDrafts[item.id]?.comments ?? [] }
}

struct FilesView: View {
    let files: [ChangedFile]
    let isLoading: Bool
    let review: DiffReview

    var body: some View {
        LazyVStack(spacing: 12) {
            ForEach(files) { FileDiff(file: $0, startsExpanded: files.count <= 5, review: review) }
            if files.isEmpty {
                if isLoading { ProgressView() } else { Text("No changed files").foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct FileDiff: View {
    let file: ChangedFile
    let review: DiffReview
    @State private var expanded: Bool
    @State private var showsAll = false

    /// Very large patches start truncated to keep scrolling smooth.
    private static let limit = 600

    init(file: ChangedFile, startsExpanded: Bool, review: DiffReview) {
        self.file = file
        self.review = review
        _expanded = State(initialValue: startsExpanded)
    }

    private var threads: [ReviewThread] { review.threads.filter { $0.path == file.filename && !$0.isOutdated } }
    private var drafts: [DraftComment] { review.drafts.filter { $0.range.path == file.filename } }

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
                    let comments = threads.reduce(0) { $0 + $1.comments.count } + drafts.count
                    if comments > 0 {
                        Label("\(comments)", systemImage: "bubble.right").foregroundStyle(.secondary)
                    }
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
            let lines = DiffLine.parse(patch)
            let shown = showsAll ? lines : Array(lines.prefix(Self.limit))
            let placed = Placement(lines: shown, threads: threads, drafts: drafts,
                                   composing: review.composer.range.flatMap { $0.path == file.filename ? $0 : nil },
                                   editing: review.composer.editing)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(shown) { line in
                    DiffRow(line: line, isSelected: placed.selected?.contains(line.id) == true,
                            canComment: review.canWrite && line.anchor != nil) { extending in
                        review.composer.select(line, path: file.filename, in: lines, extending: extending)
                    }
                    if let attached = placed.attached[line.id] {
                        annotations(attached)
                    }
                }
            }
            .padding(.vertical, 6)
            if lines.count > shown.count {
                Button("Show \(lines.count - shown.count) more lines") { showsAll = true }
                    .buttonStyle(.link)
                    .font(.caption)
                    .padding(10)
            }
            if !placed.loose.isEmpty {
                annotations(placed.loose)
            }
        } else {
            Text("Binary file or diff too large to display.")
                .font(.caption).foregroundStyle(.secondary).padding(10)
            let all = threads.map(Annotation.thread) + drafts.map(Annotation.draft)
            if !all.isEmpty { annotations(all) }
        }
    }

    private func annotations(_ list: [Annotation]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(list) { annotation in
                switch annotation {
                case .thread(let thread):
                    ThreadCard(thread: thread, itemAuthor: review.item.author, actions: review.actions)
                case .draft(let draft):
                    PendingComment(draft: draft, edit: { review.composer.edit(draft) },
                                   remove: { review.store.removeDraft(draft.id, from: review.item) })
                case .composer:
                    LineComposer(review: review)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private enum Annotation: Identifiable {
    case thread(ReviewThread)
    case draft(DraftComment)
    case composer

    var id: String {
        switch self {
        case .thread(let thread): thread.id
        case .draft(let draft): draft.id.uuidString
        case .composer: "composer"
        }
    }
}

/// Which comments go under which line of a file.
private struct Placement {
    var attached: [DiffLine.ID: [Annotation]] = [:]
    /// Comments whose line isn't among those shown.
    var loose: [Annotation] = []
    /// The lines the comment being written covers.
    var selected: ClosedRange<DiffLine.ID>?

    init(lines: [DiffLine], threads: [ReviewThread], drafts: [DraftComment],
         composing: LineRange?, editing: DraftComment.ID?) {
        for thread in threads {
            add(.thread(thread), at: thread.line.flatMap { number in lines.first { $0.matches(thread.side, number) } })
        }
        // The one being rewritten is shown as the composer instead.
        for draft in drafts where draft.id != editing {
            add(.draft(draft), at: draft.range.indices(in: lines).map { lines[$0.upperBound] })
        }
        if let composing {
            let covered = composing.indices(in: lines)
            selected = covered.map { lines[$0.lowerBound].id...lines[$0.upperBound].id }
            add(.composer, at: covered.map { lines[$0.upperBound] })
        }
    }

    private mutating func add(_ annotation: Annotation, at line: DiffLine?) {
        if let line {
            attached[line.id, default: []].append(annotation)
        } else {
            loose.append(annotation)
        }
    }
}

private struct DiffRow: View {
    let line: DiffLine
    let isSelected: Bool
    let canComment: Bool
    let comment: (_ extending: Bool) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            number(line.old)
            number(line.new)
            ZStack {
                if canComment {
                    Button {
                        comment(NSEvent.modifierFlags.contains(.shift))
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 15, height: 15)
                            .background(Theme.blue, in: .rect(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .opacity(hovering ? 1 : 0)
                    .help("Comment on this line. Shift-click to cover several lines.")
                    .accessibilityLabel("Comment on line \(line.new ?? line.old ?? 0)")
                }
            }
            .frame(width: 22, height: 15)
            Text(line.text.isEmpty ? " " : line.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 10)
        }
        .font(.system(.caption, design: .monospaced))
        .padding(.vertical, 1)
        .background(isSelected ? Color.yellow.opacity(0.28) : DiffColor.background(for: line.text[...]))
        .onHover { hovering = $0 }
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "")
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: 38, alignment: .trailing)
    }
}

/// The box a line comment is typed into.
private struct LineComposer: View {
    let review: DiffReview
    @FocusState private var focused: Bool

    private var composer: ReviewComposer { review.composer }
    private var text: String { composer.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        @Bindable var composer = review.composer
        VStack(alignment: .leading, spacing: 8) {
            Text(composer.range?.label ?? "").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TextField("Leave a comment… Markdown is supported", text: $composer.text, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(3...12)
                .focused($focused)
                .padding(10)
                .background(Theme.canvas, in: .rect(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line))
            HStack(spacing: 10) {
                Button(composer.editing == nil ? "Add to Review" : "Save") { keep() }
                    .buttonStyle(ActionStyle(prominent: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(text.isEmpty)
                    .help("Hold this comment until you submit your review (⌘↩)")
                if composer.editing == nil {
                    Button("Comment Now") {
                        if let range = composer.range { review.postNow(range, text) }
                    }
                    .buttonStyle(ActionStyle())
                    .disabled(text.isEmpty || !review.canPost)
                    .help("Post this comment on its own, straight away")
                }
                Button("Cancel") { composer.close() }
                    .buttonStyle(ActionStyle(color: .primary))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .card(padding: 12)
        // After a turn of the run loop: set any earlier, the field isn't in the window yet and focus goes elsewhere.
        .task(id: composer.range) {
            try? await Task.sleep(for: .milliseconds(50))
            focused = true
        }
    }

    private func keep() {
        guard let range = composer.range else { return }
        if let id = composer.editing {
            review.store.updateDraft(DraftComment(id: id, range: range, body: text), of: review.item)
        } else {
            review.store.addDraft(DraftComment(range: range, body: text), to: review.item)
        }
        composer.close()
    }
}

private struct PendingComment: View {
    let draft: DraftComment
    let edit: () -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Pill(text: "Pending", color: .orange)
                Text(draft.range.label).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Edit", systemImage: "pencil", action: edit)
                Button("Delete", systemImage: "trash", role: .destructive, action: remove)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            MarkdownView(text: draft.body)
        }
        .card(padding: 12)
    }
}
